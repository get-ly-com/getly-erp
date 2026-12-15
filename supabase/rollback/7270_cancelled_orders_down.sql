select cron.unschedule('cancelled-orders-daily') where exists (select 1 from cron.job where jobname = 'cancelled-orders-daily');
drop function if exists analytics.cn7270_notify_all();
drop function if exists analytics.cancelled_orders(uuid);
drop function if exists analytics.cn7270_build(uuid, date);
drop function if exists analytics.cn7270_money(jsonb);
drop function if exists analytics.cn7270_orders(uuid, date, date);
drop function if exists analytics.cn7270_reason_group(text);
