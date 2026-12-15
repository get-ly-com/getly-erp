select cron.unschedule('small-order-cost-daily') where exists (select 1 from cron.job where jobname = 'small-order-cost-daily');
drop function if exists analytics.soc_notify_all();
drop function if exists analytics.soc_set_handling_cost(uuid, numeric);
drop function if exists analytics.small_order_cost(uuid, int);
drop function if exists analytics.soc_build(uuid, date, int);
drop function if exists analytics.soc_orders(uuid, date, date);
drop function if exists analytics.soc_round_up(numeric);
drop function if exists analytics.soc_default_cost();
drop table if exists analytics.soc_settings;
