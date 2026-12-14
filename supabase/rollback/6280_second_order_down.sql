select cron.unschedule('second-order-weekly') where exists (select 1 from cron.job where jobname = 'second-order-weekly');
drop function if exists analytics.second_order_tick();
drop function if exists analytics.second_order_task(uuid, uuid);
drop function if exists analytics.second_order_mark(uuid, uuid, text, int, text);
drop function if exists analytics.second_order_view(uuid, int);
drop function if exists analytics.second_order_list(uuid);
drop function if exists analytics.second_order_scan(uuid);
drop function if exists analytics.second_order_rules();
drop table if exists analytics.second_order_marks;
